import Foundation
import InfinitaryKit

public enum ComposerConstants {
    public static let pasteChipLines = 20
    public static let pasteChipChars = 2_000
    public static let pasteFilesMax = 4
    public static let pasteFileNameMaxChars = 120
    public static let pasteFileMaxBytes = 5 * 1024 * 1024
    public static let converseTextMaxChars = 20_000
    public static let cardReplyMaxChars = 4_000
    public static let countFromRatio = 0.8
    public static let turnImagesMax = 4
    public static let turnImageMaxBytes = 5 * 1024 * 1024
    public static let messagePicturesMaxBytes = 25 * 1024 * 1024
    public static let takeBackWindowMs: Double = 60_000
    public static let chosenFilesMax = 20
    public static let lineCap = 8
    public static let sendSize: CGFloat = 32
    public static let rowGap: CGFloat = 10
    public static let fieldPad: CGFloat = 8

    /// Truncates `value` so `result.utf16.count <= maxUnits` (and `unicodeScalars.count <= maxUnits`),
    /// preserving `Character` boundaries where possible and falling back to `UnicodeScalar` boundaries
    /// if a single leading grapheme cluster exceeds `maxUnits`.
    public static func truncateUTF16(_ value: String, maxUnits: Int) -> String {
        guard maxUnits > 0 else { return "" }
        guard value.utf16.count > maxUnits else { return value }
        var endIndex = value.startIndex
        var used = 0
        var idx = value.startIndex
        while idx < value.endIndex {
            let next = value.index(after: idx)
            let units = value.utf16.distance(from: idx, to: next)
            if used + units > maxUnits {
                break
            }
            used += units
            endIndex = next
            idx = next
        }
        if endIndex > value.startIndex {
            return String(value[..<endIndex])
        }
        var scalarEnd = value.unicodeScalars.startIndex
        var scalarUsed = 0
        var sIdx = value.unicodeScalars.startIndex
        while sIdx < value.unicodeScalars.endIndex {
            let units = value.unicodeScalars[sIdx].utf16.count
            if scalarUsed + units > maxUnits {
                break
            }
            scalarUsed += units
            sIdx = value.unicodeScalars.index(after: sIdx)
            scalarEnd = sIdx
        }
        return String(value.unicodeScalars[..<scalarEnd])
    }
}

public enum ComposerLimitBand: Equatable, Sendable {
    case none
    case near(count: Int, max: Int)
    case over(count: Int, max: Int)
}

public enum ComposerNoticeKind: Equatable, Sendable {
    case tooLong
    case tooLargeForHome
    case notSent
    case filesPreparing
    case filesMax
    case fileTooBig
    case fileShortcut
    case fileFolder
    case fileNotLocal
    case folderProject
    case folderNotProject
    case pictureTooBig
    case picturesMax
    case picturesBudget

    public var message: String {
        switch self {
        case .tooLong:
            PhoneMessages.composerTooLongShorten()
        case .tooLargeForHome:
            PhoneMessages.composerTooLargeForHome()
        case .notSent:
            "That message did not send." // i18n-exempt: pending M4B catalog pass
        case .filesPreparing:
            "Still reading attached files." // i18n-exempt: pending M4B catalog pass
        case .filesMax:
            "Up to 4 files per message." // i18n-exempt: pending M4B catalog pass
        case .fileTooBig:
            "That text is over 5 MB." // i18n-exempt: pending M4B catalog pass
        case .fileShortcut:
            "Shortcuts cannot be attached." // i18n-exempt: pending M4B catalog pass
        case .fileFolder:
            "Folders cannot be attached here." // i18n-exempt: pending M4B catalog pass
        case .fileNotLocal:
            "Only files saved on this Mac can be attached." // i18n-exempt: pending M4B catalog pass
        case .folderProject:
            PhoneMessages.composerFolderProject()
        case .folderNotProject:
            PhoneMessages.composerFolderNotProject()
        case .pictureTooBig:
            "That picture is over 5 MB." // i18n-exempt: pending M4B catalog pass
        case .picturesMax:
            "Up to 4 pictures per message." // i18n-exempt: pending M4B catalog pass
        case .picturesBudget:
            PhoneMessages.composerPicturesBudget(max: "25 MB")
        }
    }
}

public struct PastedTextItem: Identifiable, Equatable, Sendable {
    public let id: String
    public let text: String
    public let name: String?

    public init(id: String = UUID().uuidString, text: String, name: String? = nil) {
        self.id = id
        self.text = text
        self.name = name
    }

    public var byteCount: Int { text.utf8.count }

    public var lineCount: Int {
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        return normalized.split(separator: "\n", omittingEmptySubsequences: false).count
    }

    public var title: String {
        if let name, !name.isEmpty { return name }
        let firstNonBlank = text
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first(where: { !$0.isEmpty })
        return firstNonBlank.map { String($0.prefix(64)) } ?? "Pasted text" // i18n-exempt: fallback chip title
    }

    public var subtitle: String {
        let kb = max(1, Int(ceil(Double(byteCount) / 1024.0)))
        if name != nil {
            return "\(kb) KB · \(PhoneMessages.fileReady())"
        }
        return "\(PhoneMessages.composerLines(count: lineCount)) · \(kb) KB"
    }

    public var preview: String {
        let limit = 240
        if text.count <= limit { return text }
        return String(text.prefix(limit))
    }
}

public struct ImageAttachmentItem: Identifiable, Equatable, Sendable {
    public let id: String
    public let mimeType: String
    public let data: Data
    public let name: String?

    public init(id: String = UUID().uuidString, mimeType: String, data: Data, name: String? = nil) {
        self.id = id
        self.mimeType = mimeType
        self.data = data
        self.name = name
    }

    public var base64Data: String { data.base64EncodedString() }
}

public struct PendingFileItem: Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String

    public init(id: String = UUID().uuidString, name: String) {
        self.id = id
        self.name = name
    }
}

public struct LastSentTurn: Equatable, Sendable {
    public let text: String
    public let pastes: [PastedTextItem]
    public let images: [ImageAttachmentItem]
    public let askId: String?
    public let sentAtMs: Double?

    public init(
        text: String,
        pastes: [PastedTextItem],
        images: [ImageAttachmentItem],
        askId: String? = nil,
        sentAtMs: Double? = nil
    ) {
        self.text = text
        self.pastes = pastes
        self.images = images
        self.askId = askId
        self.sentAtMs = sentAtMs
    }
}

public struct ConverseContextHints: Equatable, Sendable {
    public let visibleCardId: String?
    public let taskId: String?
    public let pastCardId: String?
    public let focusedProjectId: String?
    public let allProjects: Bool

    public init(
        visibleCardId: String? = nil,
        taskId: String? = nil,
        pastCardId: String? = nil,
        focusedProjectId: String? = nil,
        allProjects: Bool = false
    ) {
        self.visibleCardId = visibleCardId
        self.taskId = taskId
        self.pastCardId = pastCardId
        self.focusedProjectId = focusedProjectId
        self.allProjects = allProjects
    }
}

public enum ComposerHelpers {
    public static func normalizeNewlines(_ raw: String) -> String {
        raw.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
    }

    /// Strips leading blank lines and trailing whitespace while preserving first-line indentation and interior blank lines.
    public static func composeTurnText(_ draft: String) -> String {
        var text = normalizeNewlines(draft)
        while let range = text.range(of: #"^(?:[ \t]*\n)+"#, options: .regularExpression) {
            text.removeSubrange(range)
        }
        while let range = text.range(of: #"\s+$"#, options: .regularExpression) {
            text.removeSubrange(range)
        }
        return text
    }

    public static func shouldChipPaste(_ raw: String) -> Bool {
        let normalized = normalizeNewlines(raw)
        if normalized.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return false
        }
        if normalized.count > ComposerConstants.pasteChipChars {
            return true
        }
        let lineCount = normalized.split(separator: "\n", omittingEmptySubsequences: false).count
        return lineCount > ComposerConstants.pasteChipLines
    }

    public static func limitBand(count: Int, max: Int = ComposerConstants.converseTextMaxChars) -> ComposerLimitBand {
        if count > max { return .over(count: count, max: max) }
        if Double(count) >= Double(max) * ComposerConstants.countFromRatio {
            return .near(count: count, max: max)
        }
        return .none
    }

    public static func fittingHint(
        candidates: [String],
        availableWidth: CGFloat,
        measureWidth: (String) -> CGFloat
    ) -> String {
        for candidate in candidates where measureWidth(candidate) <= availableWidth {
            return candidate
        }
        return candidates.last ?? ""
    }

    public static func buildConverseArgs(
        draft: String,
        pastes: [PastedTextItem],
        images: [ImageAttachmentItem],
        hints: ConverseContextHints,
        replaces: String?
    ) -> [Any] {
        let text = composeTurnText(draft)
        let hasStructuredFields = !pastes.isEmpty
            || !images.isEmpty
            || hints.visibleCardId != nil
            || hints.taskId != nil
            || hints.pastCardId != nil
            || hints.focusedProjectId != nil
            || hints.allProjects
            || replaces != nil

        if !hasStructuredFields {
            return [text]
        }

        var payload: [String: Any] = [:]
        if !text.isEmpty { payload["text"] = text }
        if !pastes.isEmpty {
            payload["files"] = pastes.map { paste -> [String: Any] in
                var entry: [String: Any] = ["text": paste.text]
                if let name = paste.name {
                    entry["name"] = ComposerConstants.truncateUTF16(name, maxUnits: ComposerConstants.pasteFileNameMaxChars)
                }
                return entry
            }
        }
        if !images.isEmpty {
            payload["images"] = images.map { image -> [String: Any] in
                var entry: [String: Any] = [
                    "mimeType": image.mimeType,
                    "data": image.base64Data,
                ]
                if let name = image.name {
                    entry["name"] = ComposerConstants.truncateUTF16(name, maxUnits: ComposerConstants.pasteFileNameMaxChars)
                }
                return entry
            }
        }
        if let v = hints.visibleCardId { payload["visibleCardId"] = v }
        if let t = hints.taskId { payload["taskId"] = t }
        if let p = hints.pastCardId { payload["pastCardId"] = p }
        if let f = hints.focusedProjectId { payload["focusedProjectId"] = f }
        if hints.allProjects { payload["allProjects"] = true }
        if let replaces { payload["replaces"] = replaces }
        return [payload]
    }
}
