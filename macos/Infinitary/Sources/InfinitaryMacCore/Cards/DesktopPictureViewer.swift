import AppKit
import InfinitaryKit
import InfinitaryUI
import SwiftUI

/// Swift port of `src/shared/cardNoteMarks.ts`: geometry for Point-At box & freehand line marks on card pictures.
public enum PictureMarkGeometry {
    public static let maxLinePoints = 256

    public struct PictureSize: Equatable, Sendable {
        public var width: Double
        public var height: Double

        public init(width: Double, height: Double) {
            self.width = width
            self.height = height
        }
    }

    public struct PlacePoint: Equatable, Sendable {
        public var x: Double
        public var y: Double
        public var w: Double?

        public init(x: Double, y: Double, w: Double? = nil) {
            self.x = x
            self.y = y
            self.w = w
        }
    }

    public struct PlaceBox: Equatable, Sendable {
        public var x: Double
        public var y: Double
        public var width: Double
        public var height: Double

        public init(x: Double, y: Double, width: Double, height: Double) {
            self.x = x
            self.y = y
            self.width = width
            self.height = height
        }
    }

    public struct NotePlace: Equatable, Sendable {
        public var width: Double
        public var height: Double
        public var picture: Int?
        public var box: PlaceBox?
        public var lines: [[PlacePoint]]?

        public init(
            width: Double,
            height: Double,
            picture: Int? = nil,
            box: PlaceBox? = nil,
            lines: [[PlacePoint]]? = nil
        ) {
            self.width = width
            self.height = height
            self.picture = picture
            self.box = box
            self.lines = lines
        }

        public init?(json: PhoneJSON) {
            guard let width = json["width"].numeric, let height = json["height"].numeric else { return nil }
            self.width = width
            self.height = height
            self.picture = json["picture"].numeric.map(Int.init)
            if json["box"] != .null,
               let x = json["box"]["x"].numeric,
               let y = json["box"]["y"].numeric,
               let w = json["box"]["width"].numeric,
               let h = json["box"]["height"].numeric {
                self.box = PlaceBox(x: x, y: y, width: w, height: h)
            } else {
                self.box = nil
            }
            let rawLines = json["lines"].list
            if !rawLines.isEmpty {
                self.lines = rawLines.map { line in
                    line.list.compactMap { pt in
                        guard let x = pt["x"].numeric, let y = pt["y"].numeric else { return nil }
                        return PlacePoint(x: x, y: y, w: pt["w"].numeric)
                    }
                }
            } else {
                self.lines = nil
            }
        }

        public func toPhoneJSON() -> PhoneJSON {
            var dict: [String: PhoneJSON] = [
                "width": .number(Double(max(1, Int(width.rounded())))),
                "height": .number(Double(max(1, Int(height.rounded())))),
            ]
            if let picture, picture >= 1 {
                dict["picture"] = .number(Double(picture))
            }
            if let box {
                dict["box"] = .object([
                    "x": .number(Double(max(0, Int(box.x.rounded())))),
                    "y": .number(Double(max(0, Int(box.y.rounded())))),
                    "width": .number(Double(max(0, Int(box.width.rounded())))),
                    "height": .number(Double(max(0, Int(box.height.rounded())))),
                ])
            }
            if let lines {
                dict["lines"] = .array(lines.map { line in
                    .array(line.map { pt in
                        var fields: [String: PhoneJSON] = [
                            "x": .number(Double(max(0, Int(pt.x.rounded())))),
                            "y": .number(Double(max(0, Int(pt.y.rounded())))),
                        ]
                        if let w = pt.w { fields["w"] = .number(Double(max(1, Int(w.rounded())))) }
                        return .object(fields)
                    })
                })
            }
            return .object(dict)
        }
    }

    private static func clamp(_ value: Double, _ low: Double, _ high: Double) -> Double {
        min(max(value, low), high)
    }

    public static func markUnit(_ size: PictureSize) -> Double {
        max(1.0, max(size.width, size.height) / 500.0)
    }

    public static func boxPlace(size: PictureSize, from: CGPoint, to: CGPoint) -> NotePlace {
        let left = clamp(min(from.x, to.x), 0, size.width).rounded()
        let top = clamp(min(from.y, to.y), 0, size.height).rounded()
        let right = clamp(max(from.x, to.x), 0, size.width).rounded()
        let bottom = clamp(max(from.y, to.y), 0, size.height).rounded()
        return NotePlace(
            width: size.width,
            height: size.height,
            box: PlaceBox(x: left, y: top, width: right - left, height: bottom - top)
        )
    }

    public static func linePlace(size: PictureSize, points: [PlacePoint]) -> NotePlace? {
        var drawn: [PlacePoint] = []
        for point in points {
            let next = PlacePoint(
                x: clamp(point.x, 0, size.width).rounded(),
                y: clamp(point.y, 0, size.height).rounded(),
                w: point.w.map { max(1, $0.rounded()) }
            )
            if let last = drawn.last, last.x == next.x && last.y == next.y { continue }
            drawn.append(next)
        }
        guard !drawn.isEmpty else { return nil }
        let kept: [PlacePoint]
        if drawn.count <= maxLinePoints {
            kept = drawn
        } else {
            kept = (0..<maxLinePoints).map { at in
                let idx = Int((Double(at) * Double(drawn.count - 1) / Double(maxLinePoints - 1)).rounded())
                return drawn[idx]
            }
        }
        return NotePlace(width: size.width, height: size.height, lines: [kept])
    }

    public static func middleBox(size: PictureSize) -> NotePlace {
        let width = max(1, (size.width / 4.0).rounded())
        let height = max(1, (size.height / 4.0).rounded())
        return NotePlace(
            width: size.width,
            height: size.height,
            box: PlaceBox(
                x: ((size.width - width) / 2.0).rounded(),
                y: ((size.height - height) / 2.0).rounded(),
                width: width,
                height: height
            )
        )
    }

    public static func keyStep(size: PictureSize) -> Double {
        max(1, (max(size.width, size.height) / 100.0).rounded())
    }

    public static func movedBox(_ place: NotePlace, dx: Double, dy: Double) -> NotePlace {
        guard var box = place.box else { return place }
        box.x = clamp(box.x + dx, 0, max(0, place.width - box.width))
        box.y = clamp(box.y + dy, 0, max(0, place.height - box.height))
        var next = place
        next.box = box
        return next
    }

    public static func sizedBox(_ place: NotePlace, dw: Double, dh: Double) -> NotePlace {
        guard var box = place.box else { return place }
        box.width = clamp(box.width + dw, 1, max(1, place.width - box.x))
        box.height = clamp(box.height + dh, 1, max(1, place.height - box.y))
        var next = place
        next.box = box
        return next
    }

    public static func badgeCenter(place: NotePlace, unit: Double) -> CGPoint {
        let startX: Double
        let startY: Double
        if let box = place.box {
            startX = box.x
            startY = box.y
        } else if let firstPt = place.lines?.first?.first {
            startX = firstPt.x
            startY = firstPt.y
        } else {
            startX = 0
            startY = 0
        }
        let radius = 8.0 * unit
        let isSpot = place.box.map { $0.width == 0 && $0.height == 0 } ?? false
        let away = (radius + (isSpot ? 6.0 * unit : 0)) / 2.0.squareRoot()
        return CGPoint(
            x: clamp(startX - away, radius, max(radius, place.width - radius)),
            y: clamp(startY - away, radius, max(radius, place.height - radius))
        )
    }
}

public enum DesktopMarkTool: String, Sendable {
    case box
    case line
}

/// Desktop Picture Viewer wrapping `InfinitaryUI.CardMediaView` with `⌘S` save (`NSSavePanel` / testable seam),
/// `⇧⌘A` Point-At Canvas (`Box` / `Line` marks + `PhoneNoteEditor`), keyboard paging (`←`/`→`/`Home`/`End`),
/// `Z` zoom toggle, and `Esc` priority (exits Point-At first, then dismisses viewer).
public struct DesktopPictureViewer: View {
    public let presentation: PhoneJSON
    public let session: ReadOnlySession
    public let cardID: String?
    public let takesNotes: Bool
    public let queuedNotes: [PhoneJSON]
    public var focusRouter: FocusRouter? = nil
    public var onQueueNote: (@MainActor (PhoneJSON) -> Void)? = nil
    public var savePictureHandler: (@MainActor (Data, String) async -> Bool)? = nil
    public let onDismiss: @MainActor () -> Void

    @State private var selectedIndex: Int
    @State private var pointAt = false
    @State private var tool: DesktopMarkTool = .box
    @State private var draftPlace: PictureMarkGeometry.NotePlace?
    @State private var dragStart: CGPoint?
    @State private var dragLine: [PictureMarkGeometry.PlacePoint] = []
    @State private var activePick: PhoneNotePick?
    @State private var saveStatus: String?
    @FocusState private var noteFocused: Bool

    public init(
        presentation: PhoneJSON,
        session: ReadOnlySession,
        cardID: String? = nil,
        takesNotes: Bool = false,
        queuedNotes: [PhoneJSON] = [],
        focusRouter: FocusRouter? = nil,
        onQueueNote: (@MainActor (PhoneJSON) -> Void)? = nil,
        savePictureHandler: (@MainActor (Data, String) async -> Bool)? = nil,
        onDismiss: @escaping @MainActor () -> Void
    ) {
        self.presentation = presentation
        self.session = session
        self.cardID = cardID
        self.takesNotes = takesNotes
        self.queuedNotes = queuedNotes
        self.focusRouter = focusRouter
        self.onQueueNote = onQueueNote
        self.savePictureHandler = savePictureHandler
        self.onDismiss = onDismiss
        _selectedIndex = State(initialValue: Int(presentation["index"].numeric ?? 0))
    }

    private var pictures: [PhoneJSON] {
        presentation["pictures"].list
    }

    private var isDemo: Bool {
        presentation["type"].text == "demo"
    }

    public var body: some View {
        VStack(spacing: 0) {
            if !isDemo && takesNotes {
                pointAtBar
            }

            CardMediaView(
                presentation: presentation,
                session: session,
                onIndex: { newIndex in
                    selectedIndex = newIndex
                    draftPlace = nil
                    activePick = nil
                },
                selected: isDemo ? nil : selectedIndex,
                onSavePicture: { source, alt in
                    Task { @MainActor in
                        await saveCurrentPicture(source: source, alt: alt)
                    }
                },
                pictureOverlay: { picture, viewSize in
                    pictureCanvasOverlay(picture: picture, viewSize: viewSize)
                }
            )
            .overlay(alignment: .bottomLeading) {
                if let saveStatus {
                    Text(saveStatus)
                        .font(DesignTokens.caption)
                        .foregroundStyle(PhoneTheme.text)
                        .padding(.horizontal, DesignTokens.space3)
                        .padding(.vertical, DesignTokens.space2)
                        .background(PhoneTheme.raised, in: Capsule())
                        .overlay { Capsule().strokeBorder(PhoneTheme.line) }
                        .padding(DesignTokens.space4)
                        .accessibilityIdentifier("viewer-save-status")
                }
            }
            .overlay(alignment: .bottom) {
                if activePick != nil {
                    PhoneNoteEditor(
                        pick: $activePick,
                        focused: $noteFocused,
                        compact: false,
                        onQueue: { _ in
                            if let written = activePick?.written {
                                onQueueNote?(written)
                            }
                            activePick = nil
                            draftPlace = nil
                            pointAt = false
                        }
                    )
                    .frame(maxWidth: 420)
                    .padding(DesignTokens.space4)
                }
            }
        }
        .frame(minWidth: 680, minHeight: 520)
        .background(PhoneTheme.background)
        .focusable()
        .focusEffectDisabled()
        .onAppear {
            focusRouter?.isViewerOpen = true
            focusRouter?.closeViewerAction = { handleEscape() }
            focusRouter?.saveViewerPictureAction = { triggerSaveCurrentPicture() }
            focusRouter?.toggleViewerPointAtAction = { togglePointAt() }
        }
        .onDisappear {
            focusRouter?.isViewerOpen = false
            focusRouter?.closeViewerAction = nil
            focusRouter?.saveViewerPictureAction = nil
            focusRouter?.toggleViewerPointAtAction = nil
        }
        .onKeyPress(.escape) {
            handleEscape()
            return .handled
        }
        .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow]) { press in
            let shift = press.modifiers.contains(.shift)
            switch press.key {
            case .leftArrow: return handleArrow(dx: -1, dy: 0, shift: shift)
            case .rightArrow: return handleArrow(dx: 1, dy: 0, shift: shift)
            case .upArrow: return handleArrow(dx: 0, dy: -1, shift: shift)
            case .downArrow: return handleArrow(dx: 0, dy: 1, shift: shift)
            default: return .ignored
            }
        }
        .onKeyPress(.home) {
            guard !isDemo, !pictures.isEmpty else { return .ignored }
            selectedIndex = 0
            return .handled
        }
        .onKeyPress(.end) {
            guard !isDemo, !pictures.isEmpty else { return .ignored }
            selectedIndex = pictures.count - 1
            return .handled
        }
        .onKeyPress(.return) {
            guard pointAt, let draft = draftPlace, activePick == nil else { return .ignored }
            openNoteEditor(for: draft)
            return .handled
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("desktop-picture-viewer")
    }

    private var pointAtBar: some View {
        HStack(spacing: DesignTokens.space2) {
            Button {
                togglePointAt()
            } label: {
                Label(PhoneCardCopy.pointAt, systemImage: "scope")
                    .font(DesignTokens.caption)
                    .foregroundStyle(pointAt ? PhoneTheme.accent : PhoneTheme.secondary)
                    .padding(.horizontal, DesignTokens.space2)
                    .padding(.vertical, 4)
                    .background(
                        pointAt ? PhoneTheme.accentDim : PhoneTheme.panel,
                        in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                    )
                    .overlay {
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(pointAt ? PhoneTheme.accent : PhoneTheme.line)
                    }
            }
            .buttonStyle(.plain)
            .keyboardShortcut("a", modifiers: [.command, .shift])
            .accessibilityIdentifier("viewer-point-at")

            if pointAt {
                toolButton(.box, title: PhoneMessages.cardNoteToolBox(), id: "viewer-tool-box")
                toolButton(.line, title: PhoneMessages.cardNoteToolLine(), id: "viewer-tool-line")

                Text(tool == .box ? PhoneMessages.cardNoteMarkHintBox() : PhoneMessages.cardNoteMarkHintLine())
                    .font(DesignTokens.caption)
                    .foregroundStyle(PhoneTheme.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 0)

            Button {
                handleEscape()
            } label: {
                Text(PhoneMessages.uiPictureViewerClose())
                    .font(DesignTokens.caption)
                    .foregroundStyle(PhoneTheme.secondary)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("viewer-close")
        }
        .padding(.horizontal, DesignTokens.space4)
        .padding(.vertical, DesignTokens.space2)
        .background(PhoneTheme.surface)
        .overlay(alignment: .bottom) {
            Rectangle().fill(PhoneTheme.line).frame(height: 1)
        }
    }

    private func toolButton(_ target: DesktopMarkTool, title: String, id: String) -> some View {
        let active = tool == target
        return Button {
            tool = target
        } label: {
            Text(title)
                .font(DesignTokens.caption)
                .foregroundStyle(active ? PhoneTheme.text : PhoneTheme.secondary)
                .padding(.horizontal, DesignTokens.space2)
                .padding(.vertical, 4)
                .background(
                    active ? PhoneTheme.accentDim : Color.clear,
                    in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                )
                .overlay {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(active ? PhoneTheme.accent : PhoneTheme.line)
                }
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id)
    }

    public func togglePointAt() {
        guard !isDemo && takesNotes else { return }
        pointAt.toggle()
        if !pointAt {
            draftPlace = nil
            activePick = nil
        }
    }

    public func triggerSaveCurrentPicture() {
        guard !isDemo,
              pictures.indices.contains(selectedIndex),
              let source = pictures[selectedIndex]["src"].text else {
            return
        }
        let alt = pictures[selectedIndex]["alt"].text ?? ""
        Task { @MainActor in
            await saveCurrentPicture(source: source, alt: alt)
        }
    }

    public func handleEscape() {
        if activePick != nil {
            activePick = nil
            return
        }
        if pointAt {
            pointAt = false
            draftPlace = nil
            return
        }
        onDismiss()
    }

    static func nextMarkPlace(
        current draftPlace: PictureMarkGeometry.NotePlace?,
        size: PictureMarkGeometry.PictureSize,
        pictureNumber: Int,
        dx: Double,
        dy: Double,
        shift: Bool
    ) -> PictureMarkGeometry.NotePlace {
        var current = draftPlace ?? PictureMarkGeometry.middleBox(size: size)
        if current.picture == nil {
            current.picture = max(1, pictureNumber)
        }
        let step = PictureMarkGeometry.keyStep(size: size)
        return shift
            ? PictureMarkGeometry.sizedBox(current, dw: dx * step, dh: dy * step)
            : PictureMarkGeometry.movedBox(current, dx: dx * step, dy: dy * step)
    }

    @discardableResult
    func handleArrow(dx: Double, dy: Double, shift: Bool) -> KeyPress.Result {
        if pointAt && activePick == nil {
            draftPlace = Self.nextMarkPlace(
                current: draftPlace,
                size: currentPictureSize(),
                pictureNumber: selectedIndex + 1,
                dx: dx,
                dy: dy,
                shift: shift
            )
            return .handled
        }
        guard !isDemo, dy == 0, pictures.count > 1 else { return .ignored }
        let next = min(max(selectedIndex + (dx > 0 ? 1 : -1), 0), pictures.count - 1)
        selectedIndex = next
        return .handled
    }

    private func currentPictureSize() -> PictureMarkGeometry.PictureSize {
        guard pictures.indices.contains(selectedIndex) else {
            return PictureMarkGeometry.PictureSize(width: 800, height: 600)
        }
        let pic = pictures[selectedIndex]
        let w = max(1.0, pic["width"].numeric ?? 800)
        let h = max(1.0, pic["height"].numeric ?? 600)
        return PictureMarkGeometry.PictureSize(width: w, height: h)
    }

    @ViewBuilder
    private func pictureCanvasOverlay(picture: PhoneJSON, viewSize: CGSize) -> some View {
        let picW = max(1.0, picture["width"].numeric ?? Double(max(1, viewSize.width)))
        let picH = max(1.0, picture["height"].numeric ?? Double(max(1, viewSize.height)))
        let picSize = PictureMarkGeometry.PictureSize(width: picW, height: picH)
        let fitRect = Self.aspectFitRect(pictureSize: CGSize(width: picW, height: picH), in: viewSize)
        let matchingMarks: [(Int, PictureMarkGeometry.NotePlace)] = queuedNotes.enumerated().compactMap { idx, note in
            guard let place = PictureMarkGeometry.NotePlace(json: note["place"]) else { return nil }
            if let picIdx = place.picture, picIdx != selectedIndex + 1 { return nil }
            return (idx + 1, place)
        }

        ZStack {
            Canvas { context, _ in
                let scaleX = fitRect.width / picW
                let scaleY = fitRect.height / picH

                func drawPlace(_ place: PictureMarkGeometry.NotePlace, number: Int?, lit: Bool) {
                    let unit = PictureMarkGeometry.markUnit(picSize)
                    let mapPoint: (Double, Double) -> CGPoint = { px, py in
                        CGPoint(x: fitRect.minX + px * scaleX, y: fitRect.minY + py * scaleY)
                    }

                    if let box = place.box {
                        if box.width == 0 && box.height == 0 {
                            let center = mapPoint(box.x, box.y)
                            let r = 6.0 * unit * scaleX
                            let ring = Path(ellipseIn: CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2))
                            context.stroke(ring, with: .color(PhoneTheme.background), lineWidth: 4)
                            context.stroke(ring, with: .color(PhoneTheme.accent), lineWidth: 2)
                        } else {
                            let rect = CGRect(
                                x: fitRect.minX + box.x * scaleX,
                                y: fitRect.minY + box.y * scaleY,
                                width: box.width * scaleX,
                                height: box.height * scaleY
                            )
                            let path = RoundedRectangle(cornerRadius: 2).path(in: rect)
                            context.stroke(path, with: .color(PhoneTheme.background), lineWidth: 4)
                            if lit {
                                context.fill(path, with: .color(PhoneTheme.accent.opacity(0.14)))
                            }
                            context.stroke(path, with: .color(PhoneTheme.accent), lineWidth: 2)
                        }
                    }

                    for line in place.lines ?? [] where !line.isEmpty {
                        var path = Path()
                        for (i, pt) in line.enumerated() {
                            let mapped = mapPoint(pt.x, pt.y)
                            if i == 0 { path.move(to: mapped) } else { path.addLine(to: mapped) }
                        }
                        context.stroke(
                            path,
                            with: .color(PhoneTheme.background),
                            style: StrokeStyle(lineWidth: 4, lineCap: .round, lineJoin: .round)
                        )
                        context.stroke(
                            path,
                            with: .color(PhoneTheme.accent),
                            style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round)
                        )
                    }

                    if let number {
                        let badge = PictureMarkGeometry.badgeCenter(place: place, unit: unit)
                        let center = mapPoint(badge.x, badge.y)
                        let r: CGFloat = 9
                        let circle = Path(ellipseIn: CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2))
                        context.fill(circle, with: .color(PhoneTheme.accent))
                        context.stroke(circle, with: .color(PhoneTheme.background), lineWidth: 1.5)
                        context.draw(
                            Text("\(number)").font(.system(size: 10, weight: .semibold)).foregroundStyle(PhoneTheme.background),
                            at: center
                        )
                    }
                }

                for (number, place) in matchingMarks {
                    drawPlace(place, number: number, lit: false)
                }
                if let draftPlace {
                    drawPlace(draftPlace, number: matchingMarks.count + 1, lit: true)
                }
            }
            .allowsHitTesting(false)

            if pointAt && activePick == nil {
                PointAtCanvasRepresentable(
                    fitRect: fitRect,
                    pictureSize: picSize,
                    tool: tool,
                    selectedPictureNumber: selectedIndex + 1,
                    onDraftChanged: { nextDraft in
                        draftPlace = nextDraft
                    },
                    onDragEnded: { finalDraft in
                        if let finalDraft {
                            draftPlace = finalDraft
                            openNoteEditor(for: finalDraft)
                        }
                    }
                )
                .accessibilityIdentifier("viewer-point-canvas")
            }
        }
    }

    public static func makePictureNote(
        picture pic: PhoneJSON,
        index: Int,
        place: PictureMarkGeometry.NotePlace
    ) -> PhoneJSON {
        let key = ComposerConstants.truncateUTF16(pic["key"].text ?? "picture-\(index + 1)", maxUnits: 65_536)
        let start = max(0, Int((pic["part"].numeric ?? 0).rounded()))
        let line = max(1, Int((pic["line"].numeric ?? 1).rounded()))
        let rawExcerpt = pic["alt"].text ?? PhoneMessages.cardNoteMarkedPicture()
        let excerpt = ComposerConstants.truncateUTF16(rawExcerpt, maxUnits: 240)
        let rawKind = PhoneMessages.cardNotePagePicture()
        let truncatedKind = ComposerConstants.truncateUTF16(rawKind, maxUnits: 32)
        let kind = truncatedKind.isEmpty ? "picture" : truncatedKind // i18n-exempt: schema kind fallback
        var placeWithPicture = place
        if placeWithPicture.picture == nil {
            placeWithPicture.picture = max(1, Int((pic["of"].numeric ?? Double(index + 1)).rounded()))
        }
        return .object([
            "start": .number(Double(start)),
            "key": .string(key),
            "kind": .string(kind),
            "excerpt": .string(excerpt),
            "comment": .string(""),
            "line": .number(Double(line)),
            "place": placeWithPicture.toPhoneJSON(),
        ])
    }

    private func openNoteEditor(for place: PictureMarkGeometry.NotePlace) {
        let pic = pictures.indices.contains(selectedIndex) ? pictures[selectedIndex] : .null
        let note = Self.makePictureNote(picture: pic, index: selectedIndex, place: place)
        activePick = PhoneNotePick(note: note, box: .zero, queued: queuedNotes)
    }

    private func saveCurrentPicture(source: String, alt: String) async {
        do {
            let (data, ext): (Data, String)
            if source.hasPrefix("app-frame://"), let url = URL(string: source) {
                let loaded = try await CardAssets(session: session).load(url)
                data = loaded.0
                ext = Self.fileExtension(for: loaded.1, fallbackURL: url)
            } else if source.hasPrefix(CardDrawing.prefix),
                      let svg = String(source.dropFirst(CardDrawing.prefix.count)).removingPercentEncoding {
                data = Data(svg.utf8)
                ext = "svg"
            } else if source.hasPrefix("data:"), let comma = source.firstIndex(of: ",") {
                let header = String(source[source.index(source.startIndex, offsetBy: 5)..<comma])
                let payload = String(source[source.index(after: comma)...])
                if header.contains(";base64"), let decoded = Data(base64Encoded: payload) {
                    data = decoded
                } else {
                    data = Data(payload.utf8)
                }
                ext = header.contains("png") ? "png" : header.contains("jpeg") ? "jpg" : header.contains("svg") ? "svg" : "png"
            } else {
                saveStatus = PhoneMessages.uiPictureViewerSaveFailed()
                return
            }

            let sanitizedBase = alt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? "picture" // i18n-exempt: default save filename
                : PhoneCardFileStore.copyName(alt)
            let fileName = sanitizedBase.contains(".") ? sanitizedBase : "\(sanitizedBase).\(ext)"

            let saved: Bool
            if let savePictureHandler {
                saved = await savePictureHandler(data, fileName)
            } else {
                saved = Self.presentSavePanel(data: data, suggestedFileName: fileName)
            }
            saveStatus = saved ? PhoneMessages.uiPictureViewerCopied() : nil
        } catch {
            saveStatus = PhoneMessages.uiPictureViewerSaveFailed()
        }
    }

    public static func aspectFitRect(pictureSize: CGSize, in bounds: CGSize) -> CGRect {
        guard pictureSize.width > 0, pictureSize.height > 0, bounds.width > 0, bounds.height > 0 else {
            return CGRect(origin: .zero, size: bounds)
        }
        let scale = min(bounds.width / pictureSize.width, bounds.height / pictureSize.height)
        let w = pictureSize.width * scale
        let h = pictureSize.height * scale
        return CGRect(
            x: (bounds.width - w) / 2.0,
            y: (bounds.height - h) / 2.0,
            width: w,
            height: h
        )
    }

    private static func fileExtension(for mime: String, fallbackURL: URL) -> String {
        switch mime.lowercased() {
        case "image/png": "png"
        case "image/jpeg": "jpg"
        case "image/webp": "webp"
        case "image/svg+xml": "svg"
        case "image/gif": "gif"
        default: fallbackURL.pathExtension.isEmpty ? "png" : fallbackURL.pathExtension
        }
    }

    private static func presentSavePanel(data: Data, suggestedFileName: String) -> Bool {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = suggestedFileName
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return false }
        do {
            try data.write(to: url, options: .atomic)
            return true
        } catch {
            return false
        }
    }
}

private struct PointAtCanvasRepresentable: NSViewRepresentable {
    let fitRect: CGRect
    let pictureSize: PictureMarkGeometry.PictureSize
    let tool: DesktopMarkTool
    let selectedPictureNumber: Int
    let onDraftChanged: @MainActor (PictureMarkGeometry.NotePlace?) -> Void
    let onDragEnded: @MainActor (PictureMarkGeometry.NotePlace?) -> Void

    func makeNSView(context: Context) -> PointAtCanvasNSView {
        let view = PointAtCanvasNSView()
        updateNSView(view, context: context)
        return view
    }

    func updateNSView(_ view: PointAtCanvasNSView, context: Context) {
        view.fitRect = fitRect
        view.pictureSize = pictureSize
        view.tool = tool
        view.selectedPictureNumber = selectedPictureNumber
        view.onDraftChanged = onDraftChanged
        view.onDragEnded = onDragEnded
    }
}

private final class PointAtCanvasNSView: NSView {
    var fitRect: CGRect = .zero
    var pictureSize = PictureMarkGeometry.PictureSize(width: 1, height: 1)
    var tool: DesktopMarkTool = .box
    var selectedPictureNumber: Int = 1
    var onDraftChanged: (@MainActor (PictureMarkGeometry.NotePlace?) -> Void)?
    var onDragEnded: (@MainActor (PictureMarkGeometry.NotePlace?) -> Void)?

    private var dragStart: CGPoint?
    private var dragLine: [PictureMarkGeometry.PlacePoint] = []

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityIdentifier("viewer-point-canvas")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private func toPicturePoint(_ windowPoint: CGPoint) -> CGPoint {
        let local = convert(windowPoint, from: nil)
        let activeFit = fitRect.width > 0 && fitRect.height > 0 ? fitRect : bounds
        let sx = activeFit.width > 0 ? (local.x - activeFit.minX) * (pictureSize.width / activeFit.width) : 0
        let sy = activeFit.height > 0 ? (local.y - activeFit.minY) * (pictureSize.height / activeFit.height) : 0
        return CGPoint(
            x: max(0, min(pictureSize.width, sx)),
            y: max(0, min(pictureSize.height, sy))
        )
    }

    override func mouseDown(with event: NSEvent) {
        let pt = toPicturePoint(event.locationInWindow)
        dragStart = pt
        dragLine = [PictureMarkGeometry.PlacePoint(x: pt.x, y: pt.y)]
        switch tool {
        case .box:
            var place = PictureMarkGeometry.boxPlace(size: pictureSize, from: pt, to: pt)
            place.picture = selectedPictureNumber
            onDraftChanged?(place)
        case .line:
            if var place = PictureMarkGeometry.linePlace(size: pictureSize, points: dragLine) {
                place.picture = selectedPictureNumber
                onDraftChanged?(place)
            }
        }
    }

    override func mouseDragged(with event: NSEvent) {
        let pt = toPicturePoint(event.locationInWindow)
        switch tool {
        case .box:
            let start = dragStart ?? pt
            dragStart = start
            var place = PictureMarkGeometry.boxPlace(size: pictureSize, from: start, to: pt)
            place.picture = selectedPictureNumber
            onDraftChanged?(place)
        case .line:
            dragLine.append(PictureMarkGeometry.PlacePoint(x: pt.x, y: pt.y))
            if var place = PictureMarkGeometry.linePlace(size: pictureSize, points: dragLine) {
                place.picture = selectedPictureNumber
                onDraftChanged?(place)
            }
        }
    }

    override func mouseUp(with event: NSEvent) {
        let pt = toPicturePoint(event.locationInWindow)
        let finalPlace: PictureMarkGeometry.NotePlace?
        switch tool {
        case .box:
            let start = dragStart ?? pt
            var place = PictureMarkGeometry.boxPlace(size: pictureSize, from: start, to: pt)
            place.picture = selectedPictureNumber
            finalPlace = place
        case .line:
            dragLine.append(PictureMarkGeometry.PlacePoint(x: pt.x, y: pt.y))
            if var place = PictureMarkGeometry.linePlace(size: pictureSize, points: dragLine) {
                place.picture = selectedPictureNumber
                finalPlace = place
            } else {
                finalPlace = nil
            }
        }
        dragStart = nil
        dragLine = []
        onDragEnded?(finalPlace)
    }
}
