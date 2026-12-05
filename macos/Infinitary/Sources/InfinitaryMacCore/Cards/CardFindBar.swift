import InfinitaryKit
import InfinitaryUI
import SwiftUI

/// A match's place in the words it was found in, as UTF-16 offsets: `start` up to, not including, `end`.
public struct FindSpan: Equatable, Sendable {
    public let start: Int
    public let end: Int

    public init(start: Int, end: Int) {
        self.start = start
        self.end = end
    }
}

/// Folded text alongside UTF-16 `from`/`to` offset maps back to the original string.
public struct FoldedFindText: Equatable, Sendable {
    public let folded: String
    public let from: [Int]
    public let to: [Int]

    public init(folded: String, from: [Int], to: [Int]) {
        self.folded = folded
        self.from = from
        self.to = to
    }
}

/// Swift port of `src/shared/cardFind.ts` & `src/shared/searchText.ts`:
/// NFD normalization, combining-mark strip (`\p{M}`), typographic quote folding, whitespace run collapse,
/// and UTF-16 offset mapping so typed queries never cross into the sandboxed card iframe.
public enum CardFindMatcher {
    private static let singleQuotes: Set<Unicode.Scalar> = ["\u{2018}", "\u{2019}", "\u{201A}", "\u{201B}", "\u{02BC}"]
    private static let doubleQuotes: Set<Unicode.Scalar> = ["\u{201C}", "\u{201D}", "\u{201E}", "\u{201F}"]

    public static func foldForSearch(_ text: String) -> String {
        var out = String()
        out.reserveCapacity(text.count)
        for scalar in text.lowercased().unicodeScalars {
            if singleQuotes.contains(scalar) {
                out.append("'")
            } else if doubleQuotes.contains(scalar) {
                out.append("\"")
            } else {
                out.unicodeScalars.append(scalar)
            }
        }
        return out
    }

    public static func foldForFind(_ text: String) -> FoldedFindText {
        var folded = String()
        var from: [Int] = []
        var to: [Int] = []
        var at = 0
        var inSpaces = false

        for character in text {
            let charUTF16Count = character.utf16.count
            let next = at + charUTF16Count
            let isSpace = character.unicodeScalars.allSatisfy { CharacterSet.whitespacesAndNewlines.contains($0) }
            if isSpace && inSpaces {
                if !to.isEmpty {
                    to[to.count - 1] = next
                }
                at = next
                continue
            }
            inSpaces = isSpace

            let plain: String
            if isSpace {
                plain = " "
            } else {
                let decomposed = String(character).decomposedStringWithCanonicalMapping
                var stripped = String.UnicodeScalarView()
                for scalar in decomposed.unicodeScalars {
                    let cat = scalar.properties.generalCategory
                    if cat == .nonspacingMark || cat == .spacingMark || cat == .enclosingMark {
                        continue
                    }
                    stripped.append(scalar)
                }
                plain = foldForSearch(String(stripped))
            }

            let plainUTF16Count = plain.utf16.count
            if plainUTF16Count > 0 {
                for _ in 0..<plainUTF16Count {
                    from.append(at)
                    to.append(next)
                }
                folded.append(plain)
            }
            at = next
        }

        return FoldedFindText(folded: folded, from: from, to: to)
    }

    public static func findMatches(in text: String, query words: String) -> [FindSpan] {
        let wanted = foldForFind(words).folded
        guard !wanted.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }

        let result = foldForFind(text)
        let hayUnits = Array(result.folded.utf16)
        let needleUnits = Array(wanted.utf16)
        guard !needleUnits.isEmpty, hayUnits.count >= needleUnits.count else { return [] }

        var spans: [FindSpan] = []
        let origLength = text.utf16.count
        var index = 0
        while index <= hayUnits.count - needleUnits.count {
            var matched = true
            for offset in 0..<needleUnits.count where hayUnits[index + offset] != needleUnits[offset] {
                matched = false
                break
            }
            if matched {
                let end = index + needleUnits.count
                let startOffset = result.from.indices.contains(index) ? result.from[index] : 0
                let endOffset = (end > 0 && result.to.indices.contains(end - 1)) ? result.to[end - 1] : origLength
                spans.append(FindSpan(start: startOffset, end: endOffset))
                index = end
            } else {
                index += 1
            }
        }
        return spans
    }
}

/// Regions searched in reading order inside a desktop card (`cardFind.ts`).
public enum CardFindRegion: Hashable, Sendable {
    case title
    case body
    case facts
    case threadMessage(Int)
}

/// Result of matching a query across card regions, partitioned for native vs iframe highlighting.
public struct CardFindPartition: Equatable, Sendable {
    public let totalCount: Int
    public let titleSpans: [FindSpan]
    public let bodySpans: [FindSpan]
    public let factsSpans: [FindSpan]
    public let threadSpans: [Int: [FindSpan]]
    public let activeRegion: CardFindRegion?
    public let activeLocalIndex: Int?
    public let bodyLocalIndex: Int

    public init(
        totalCount: Int,
        titleSpans: [FindSpan],
        bodySpans: [FindSpan],
        factsSpans: [FindSpan],
        threadSpans: [Int: [FindSpan]],
        activeRegion: CardFindRegion?,
        activeLocalIndex: Int?,
        bodyLocalIndex: Int
    ) {
        self.totalCount = totalCount
        self.titleSpans = titleSpans
        self.bodySpans = bodySpans
        self.factsSpans = factsSpans
        self.threadSpans = threadSpans
        self.activeRegion = activeRegion
        self.activeLocalIndex = activeLocalIndex
        self.bodyLocalIndex = bodyLocalIndex
    }
}

/// Coordinates in-card find (`⌘F`, `⌘G`, `⇧⌘G`, `Esc`) across card title, sandboxed `CardWebHost`, facts, and thread.
@MainActor @Observable
public final class CardFindController {
    public var isOpen = false
    public var query = ""
    public var currentIndex = 0
    public private(set) var totalCount = 0
    public private(set) var foundQuery = ""
    public private(set) var focusSeq = 0
    public private(set) var partition = CardFindPartition(
        totalCount: 0,
        titleSpans: [],
        bodySpans: [],
        factsSpans: [],
        threadSpans: [:],
        activeRegion: nil,
        activeLocalIndex: nil,
        bodyLocalIndex: -1
    )
    public private(set) var revealBodyRect: CGRect?
    public private(set) var revealRegion: CardFindRegion?
    public private(set) var revealSeq = 0

    @ObservationIgnored private var lastBodySeq = 0
    @ObservationIgnored private var searchGeneration = 0

    public init() {}

    public func open() {
        isOpen = true
        focusSeq += 1
    }

    public func close(host: CardWebHost?) {
        searchGeneration += 1
        isOpen = false
        currentIndex = 0
        totalCount = 0
        foundQuery = ""
        revealBodyRect = nil
        revealRegion = nil
        partition = CardFindPartition(
            totalCount: 0,
            titleSpans: [],
            bodySpans: [],
            factsSpans: [],
            threadSpans: [:],
            activeRegion: nil,
            activeLocalIndex: nil,
            bodyLocalIndex: -1
        )
        let seq = lastBodySeq
        if let host, host.drawn {
            Task { @MainActor in
                _ = await host.findMark(seq: seq, spans: [], current: -1)
            }
        }
    }

    /// Pure partition computation across title, body, facts, and thread messages.
    public static func computePartition(
        query: String,
        title: String,
        bodyText: String,
        factsText: String?,
        threadMessages: [String],
        currentIndex: Int
    ) -> CardFindPartition {
        let titleSpans = CardFindMatcher.findMatches(in: title, query: query)
        let bodySpans = CardFindMatcher.findMatches(in: bodyText, query: query)
        let factsSpans = factsText.map { CardFindMatcher.findMatches(in: $0, query: query) } ?? []
        var threadSpans: [Int: [FindSpan]] = [:]
        var threadTotal = 0
        for (idx, msg) in threadMessages.enumerated() {
            let spans = CardFindMatcher.findMatches(in: msg, query: query)
            if !spans.isEmpty {
                threadSpans[idx] = spans
                threadTotal += spans.count
            }
        }

        let total = titleSpans.count + bodySpans.count + factsSpans.count + threadTotal
        guard total > 0 else {
            return CardFindPartition(
                totalCount: 0,
                titleSpans: titleSpans,
                bodySpans: bodySpans,
                factsSpans: factsSpans,
                threadSpans: threadSpans,
                activeRegion: nil,
                activeLocalIndex: nil,
                bodyLocalIndex: -1
            )
        }

        let clamped = ((currentIndex % total) + total) % total
        var cursor = clamped

        if cursor < titleSpans.count {
            return CardFindPartition(
                totalCount: total,
                titleSpans: titleSpans,
                bodySpans: bodySpans,
                factsSpans: factsSpans,
                threadSpans: threadSpans,
                activeRegion: .title,
                activeLocalIndex: cursor,
                bodyLocalIndex: -1
            )
        }
        cursor -= titleSpans.count

        if cursor < bodySpans.count {
            return CardFindPartition(
                totalCount: total,
                titleSpans: titleSpans,
                bodySpans: bodySpans,
                factsSpans: factsSpans,
                threadSpans: threadSpans,
                activeRegion: .body,
                activeLocalIndex: cursor,
                bodyLocalIndex: cursor
            )
        }
        cursor -= bodySpans.count

        if cursor < factsSpans.count {
            return CardFindPartition(
                totalCount: total,
                titleSpans: titleSpans,
                bodySpans: bodySpans,
                factsSpans: factsSpans,
                threadSpans: threadSpans,
                activeRegion: .facts,
                activeLocalIndex: cursor,
                bodyLocalIndex: -1
            )
        }
        cursor -= factsSpans.count

        for idx in threadMessages.indices {
            let count = threadSpans[idx]?.count ?? 0
            if cursor < count {
                return CardFindPartition(
                    totalCount: total,
                    titleSpans: titleSpans,
                    bodySpans: bodySpans,
                    factsSpans: factsSpans,
                    threadSpans: threadSpans,
                    activeRegion: .threadMessage(idx),
                    activeLocalIndex: cursor,
                    bodyLocalIndex: -1
                )
            }
            cursor -= count
        }

        return CardFindPartition(
            totalCount: total,
            titleSpans: titleSpans,
            bodySpans: bodySpans,
            factsSpans: factsSpans,
            threadSpans: threadSpans,
            activeRegion: nil,
            activeLocalIndex: nil,
            bodyLocalIndex: -1
        )
    }

    public func refresh(
        title: String,
        host: CardWebHost?,
        factsText: String? = nil,
        threadMessages: [String]
    ) async {
        guard isOpen else { return }
        searchGeneration += 1
        let gen = searchGeneration
        let activeQuery = query

        guard !activeQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            totalCount = 0
            currentIndex = 0
            foundQuery = activeQuery
            revealBodyRect = nil
            revealRegion = nil
            partition = Self.computePartition(
                query: activeQuery,
                title: title,
                bodyText: "",
                factsText: factsText,
                threadMessages: threadMessages,
                currentIndex: 0
            )
            if let host, host.drawn {
                _ = await host.findMark(seq: lastBodySeq, spans: [], current: -1)
            }
            return
        }

        let bodyRead = await host?.findRead()
        guard gen == searchGeneration, isOpen else { return }
        let bodySeq = bodyRead?.seq ?? lastBodySeq
        lastBodySeq = bodySeq
        let bodyText = bodyRead?.text ?? ""

        let initial = Self.computePartition(
            query: activeQuery,
            title: title,
            bodyText: bodyText,
            factsText: factsText,
            threadMessages: threadMessages,
            currentIndex: 0
        )
        let normalizedIndex = initial.totalCount > 0 ? min(currentIndex, initial.totalCount - 1) : 0
        let computed = normalizedIndex == 0 ? initial : Self.computePartition(
            query: activeQuery,
            title: title,
            bodyText: bodyText,
            factsText: factsText,
            threadMessages: threadMessages,
            currentIndex: normalizedIndex
        )

        totalCount = computed.totalCount
        currentIndex = normalizedIndex
        foundQuery = activeQuery
        partition = computed
        revealRegion = computed.activeRegion

        if let host, host.drawn {
            let pairs = computed.bodySpans.map { ($0.start, $0.end) }
            let rect = await host.findMark(seq: bodySeq, spans: pairs, current: computed.bodyLocalIndex)
            guard gen == searchGeneration, isOpen else { return }
            revealBodyRect = rect
            if rect != nil || computed.activeRegion != nil {
                revealSeq += 1
            }
        } else {
            revealBodyRect = nil
            if computed.activeRegion != nil {
                revealSeq += 1
            }
        }
    }

    public func step(
        _ delta: Int,
        title: String,
        host: CardWebHost?,
        factsText: String? = nil,
        threadMessages: [String]
    ) async {
        guard isOpen, foundQuery == query, totalCount > 0 else { return }
        currentIndex = ((currentIndex + delta) % totalCount + totalCount) % totalCount
        await refresh(title: title, host: host, factsText: factsText, threadMessages: threadMessages)
    }
}

/// Inline 28pt card-head find bar (`⌘F`, `⌘G`/`Enter` next, `⇧⌘G`/`Shift+Enter` prev, `Esc` closes find only).
public struct CardFindBar: View {
    @Bindable public var controller: CardFindController
    public let onStep: @MainActor (Int) -> Void
    public let onClose: @MainActor () -> Void

    @FocusState private var isFieldFocused: Bool

    public init(
        controller: CardFindController,
        onStep: @escaping @MainActor (Int) -> Void,
        onClose: @escaping @MainActor () -> Void
    ) {
        self.controller = controller
        self.onStep = onStep
        self.onClose = onClose
    }

    private var counted: Bool {
        controller.foundQuery == controller.query
    }

    private var hasWords: Bool {
        !controller.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var countText: String {
        guard hasWords && counted else { return "" }
        if controller.totalCount == 0 {
            return PhoneMessages.uiCardFindNone()
        }
        return PhoneMessages.uiCardFindCount(
            current: "\(controller.currentIndex + 1)",
            total: "\(controller.totalCount)"
        )
    }

    public var body: some View {
        HStack(spacing: DesignTokens.space1) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 12, weight: .regular))
                .foregroundStyle(PhoneTheme.muted)
                .accessibilityHidden(true)

            TextField(PhoneMessages.uiCardFindField(), text: $controller.query)
                .textFieldStyle(.plain)
                .font(DesignTokens.callout)
                .foregroundStyle(PhoneTheme.text)
                .focused($isFieldFocused)
                .accessibilityLabel(PhoneMessages.uiCardFindField())
                .accessibilityIdentifier("card-find-field")
                .onKeyPress(keys: [.return]) { press in
                    onStep(press.modifiers.contains(.shift) ? -1 : 1)
                    return .handled
                }
                .onKeyPress(.escape) {
                    onClose()
                    return .handled
                }

            if !countText.isEmpty {
                Text(countText)
                    .font(DesignTokens.mono)
                    .monospacedDigit()
                    .foregroundStyle(controller.totalCount == 0 ? PhoneTheme.muted : PhoneTheme.secondary)
                    .lineLimit(1)
                    .fixedSize()
                    .phoneAppKitStaticText(identifier: "card-find-count", value: countText)
            }

            findButton(
                label: PhoneMessages.uiCardFindPrevious(),
                systemImage: "chevron.up",
                id: "card-find-previous",
                disabled: controller.totalCount == 0 || !counted
            ) {
                onStep(-1)
            }

            findButton(
                label: PhoneMessages.uiCardFindNext(),
                systemImage: "chevron.down",
                id: "card-find-next",
                disabled: controller.totalCount == 0 || !counted
            ) {
                onStep(1)
            }

            findButton(
                label: PhoneMessages.uiCardFindClose(),
                systemImage: "xmark",
                id: "card-find-close",
                disabled: false
            ) {
                onClose()
            }
        }
        .padding(.leading, DesignTokens.space2)
        .padding(.trailing, 2)
        .frame(height: 28)
        .background(PhoneTheme.panel, in: RoundedRectangle(cornerRadius: DesignTokens.controlRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: DesignTokens.controlRadius, style: .continuous)
                .strokeBorder(PhoneTheme.line)
        }
        .onAppear { isFieldFocused = true }
        .onChange(of: controller.focusSeq) { _, _ in
            isFieldFocused = true
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("card-find-bar")
    }

    private func findButton(
        label: String,
        systemImage: String,
        id: String,
        disabled: Bool,
        action: @escaping @MainActor () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(disabled ? PhoneTheme.muted : PhoneTheme.secondary)
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .help(label)
        .accessibilityLabel(label)
        .accessibilityIdentifier(id)
    }
}
