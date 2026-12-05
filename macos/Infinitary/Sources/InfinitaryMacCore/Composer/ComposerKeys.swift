import Foundation

public enum EnterAction: Equatable, Sendable {
    case send
    case newline
    case ignore
}

public enum KillDirection: Equatable, Sendable {
    case lineBefore // ⌃U
    case lineAfter  // ⌃K
    case wordBefore // ⌃W
}

public struct KillResult: Equatable, Sendable {
    public let newText: String
    public let newCaret: Int
    public let killedText: String

    public init(newText: String, newCaret: Int, killedText: String) {
        self.newText = newText
        self.newCaret = newCaret
        self.killedText = killedText
    }
}

/// Pure key/chord helpers matching `src/renderer/src/design/core/composerKeys.ts` and `src/shared/composer.ts`.
public enum ComposerKeys {
    public static func enterAction(
        composing: Bool,
        recording: Bool,
        meta: Bool,
        ctrl: Bool,
        shift: Bool,
        alt: Bool,
        isRepeat: Bool,
        text: String,
        caret: Int
    ) -> EnterAction {
        if composing || recording { return .ignore }
        if meta || ctrl { return isRepeat ? .ignore : .send }
        if shift || alt { return .newline }
        if isInsideOpenFence(text: text, caret: caret) { return .newline }
        return isRepeat ? .ignore : .send
    }

    /// Resolves a UTF-16 code-unit offset to a valid `String.Index` aligned on a `Character` boundary.
    public static func utf16Index(in text: String, offset: Int) -> String.Index {
        let len = text.utf16.count
        let clamped = max(0, min(offset, len))
        if clamped == 0 { return text.startIndex }
        if clamped == len { return text.endIndex }
        var pos = clamped
        while pos > 0 {
            let idx = text.utf16.index(text.utf16.startIndex, offsetBy: pos)
            if let charIdx = idx.samePosition(in: text) {
                return charIdx
            }
            pos -= 1
        }
        return text.startIndex
    }

    /// Odd number of lines matching `/^[ \t]*```/` before UTF-16 `caret` means the cursor is inside an open fenced code block.
    public static func isInsideOpenFence(text: String, caret: Int) -> Bool {
        let idx = utf16Index(in: text, offset: caret)
        let normalizedPrefix = text[..<idx]
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let lines = normalizedPrefix.split(separator: "\n", omittingEmptySubsequences: false)
        var fenceCount = 0
        for line in lines {
            let trimmedLeading = line.drop(while: { $0 == " " || $0 == "\t" })
            if trimmedLeading.hasPrefix("```") {
                fenceCount += 1
            }
        }
        return fenceCount % 2 == 1
    }

    public static func typingSlashCommand(_ text: String) -> Bool {
        let trimmed = text.drop(while: { $0.isWhitespace })
        guard trimmed.first == "/" else { return false }
        let token = trimmed.prefix(while: { !$0.isWhitespace }).lowercased()
        return "/feedback".hasPrefix(token) // i18n-exempt: slash command syntax
    }

    public static func killRange(
        text: String,
        selection: Range<Int>,
        direction: KillDirection
    ) -> KillResult? {
        let nsText = text as NSString
        let len = nsText.length
        let startIdx = utf16Index(in: text, offset: selection.lowerBound)
        let endIdx = utf16Index(in: text, offset: max(selection.lowerBound, selection.upperBound))
        let start = text.utf16.distance(from: text.startIndex, to: startIdx)
        let end = text.utf16.distance(from: text.startIndex, to: endIdx)

        let deleteRange: NSRange
        if end > start {
            deleteRange = NSRange(location: start, length: end - start)
        } else {
            switch direction {
            case .lineBefore:
                if start == 0 { return nil }
                let search = nsText.range(of: "\n", options: .backwards, range: NSRange(location: 0, length: start))
                let lineStart = search.location == NSNotFound ? 0 : search.location + 1
                if lineStart == start {
                    // At line start: delete preceding newline (\r\n or \n)
                    if start >= 2 && nsText.character(at: start - 1) == 0x0A && nsText.character(at: start - 2) == 0x0D {
                        deleteRange = NSRange(location: start - 2, length: 2)
                    } else {
                        deleteRange = NSRange(location: start - 1, length: 1)
                    }
                } else {
                    deleteRange = NSRange(location: lineStart, length: start - lineStart)
                }
            case .lineAfter:
                if start >= len { return nil }
                let search = nsText.range(of: "\n", options: [], range: NSRange(location: start, length: len - start))
                let lineEnd: Int
                if search.location == NSNotFound {
                    lineEnd = len
                } else if search.location > start && nsText.character(at: search.location - 1) == 0x0D {
                    lineEnd = search.location - 1
                } else {
                    lineEnd = search.location
                }
                if lineEnd == start {
                    if start + 1 < len && nsText.character(at: start) == 0x0D && nsText.character(at: start + 1) == 0x0A {
                        deleteRange = NSRange(location: start, length: 2)
                    } else {
                        deleteRange = NSRange(location: start, length: 1)
                    }
                } else {
                    deleteRange = NSRange(location: start, length: lineEnd - start)
                }
            case .wordBefore:
                if start == 0 { return nil }
                let prefix = text[..<startIdx]
                let scalars = prefix.unicodeScalars
                var scalarIdx = scalars.endIndex
                while scalarIdx > scalars.startIndex {
                    let prev = scalars.index(before: scalarIdx)
                    if !CharacterSet.whitespacesAndNewlines.contains(scalars[prev]) {
                        break
                    }
                    scalarIdx = prev
                }
                while scalarIdx > scalars.startIndex {
                    let prev = scalars.index(before: scalarIdx)
                    if CharacterSet.whitespacesAndNewlines.contains(scalars[prev]) {
                        break
                    }
                    scalarIdx = prev
                }
                let alignedCursorIdx = scalarIdx.samePosition(in: text) ?? text.startIndex
                let cursor = text.utf16.distance(from: text.startIndex, to: alignedCursorIdx)
                if cursor >= start { return nil }
                deleteRange = NSRange(location: cursor, length: start - cursor)
            }
        }

        let killed = nsText.substring(with: deleteRange)
        let updated = nsText.replacingCharacters(in: deleteRange, with: "")
        return KillResult(newText: updated, newCaret: deleteRange.location, killedText: killed)
    }

    public static func joinKill(existing: String, incoming: String, direction: KillDirection) -> String {
        switch direction {
        case .lineAfter:
            existing + incoming
        case .lineBefore, .wordBefore:
            incoming + existing
        }
    }
}
